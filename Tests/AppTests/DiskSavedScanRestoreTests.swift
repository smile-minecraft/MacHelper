import DiskScan
import Foundation
@testable import MacHelper
import Testing

/// Restoring a saved scan when the Disk page opens or the location changes. While the snapshot
/// decodes, the page must not be in the state that draws the "Scan" empty state: that is the
/// flash of the start screen people saw before the chart appeared. A missing, damaged, cancelled
/// or superseded restore settles back on the empty state, from which a new scan can start.
@Suite("Disk saved-scan restore", .serialized)
@MainActor
struct DiskSavedScanRestoreTests {
    /// A scanned temporary folder and a scan cache of its own, so nothing touches the saved
    /// scans of the person running the tests.
    struct Fixture {
        let base: URL
        let folder: URL
        let cache: ScanResultCache
        let scannedAt = Date(timeIntervalSince1970: 1_700_000_000)

        init(cacheDirectory: URL? = nil) throws {
            base = FileManager.default.temporaryDirectory
                .appending(path: "disk-saved-scan-\(UUID().uuidString)")
            folder = base.appending(path: "Scanned")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 4096).write(to: folder.appending(path: "file.bin"))
            cache = ScanResultCache(directory: cacheDirectory ?? base.appending(path: "scan-results"))
        }

        var target: ScanTarget {
            ScanTarget(id: "fixture-\(base.lastPathComponent)", title: "Fixture", url: folder,
                       symbol: "internaldrive")
        }

        /// Scans the folder for real and saves the result where the model will look for it.
        func saveScan() throws {
            let result = try DiskScanner().scan(folder)
            try cache.save(result: result, scannedAt: scannedAt)
        }

        /// Replaces every saved snapshot in the cache with bytes that do not decode.
        func damageSavedScans() throws {
            let files = try FileManager.default.contentsOfDirectory(at: cache.directory,
                                                                    includingPropertiesForKeys: nil)
            #expect(!files.isEmpty)
            for file in files { try Data("not a scan snapshot".utf8).write(to: file) }
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    /// The condition `DiskAnalysisView.content` draws the "Scan" empty state for.
    static func showsScanEmptyState(_ model: DiskAnalysisModel) -> Bool {
        model.phase == .idle && model.root == nil
    }

    /// Polls until `condition` holds, failing the test when it never does.
    func waitUntil(_ description: String, timeout: Duration = .seconds(10),
                   _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                Issue.record("timed out waiting for: \(description)")
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func restoringASavedScanNeverShowsTheScanEmptyState() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.saveScan()

        let model = DiskAnalysisModel(cache: fixture.cache)
        model.targets = [fixture.target]
        model.target = fixture.target

        // From the moment the location changes until the restored tree is on screen, the page
        // must never be in its empty state.
        var sawEmptyState = Self.showsScanEmptyState(model)
        let deadline = ContinuousClock.now + .seconds(10)
        while model.root == nil, ContinuousClock.now < deadline {
            sawEmptyState = sawEmptyState || Self.showsScanEmptyState(model)
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(!sawEmptyState, "the start screen flashed while the saved scan was loading")
        #expect(model.root != nil)
        #expect(model.phase == .done)
        #expect(model.restoredAt == fixture.scannedAt)
    }

    @Test func aMissingSavedScanSettlesOnTheEmptyState() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let model = DiskAnalysisModel(cache: fixture.cache)
        model.targets = [fixture.target]
        model.target = fixture.target

        await waitUntil("the restore gives up") { model.phase != .loadingSavedScan }
        #expect(Self.showsScanEmptyState(model))
    }

    @Test func aDamagedSavedScanSettlesOnTheEmptyState() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.saveScan()
        try fixture.damageSavedScans()

        let model = DiskAnalysisModel(cache: fixture.cache)
        model.targets = [fixture.target]
        model.target = fixture.target

        await waitUntil("the restore gives up") { model.phase != .loadingSavedScan }
        #expect(Self.showsScanEmptyState(model))
    }

    @Test func switchingLocationsDropsTheEarlierRestore() async throws {
        let first = try Fixture()
        defer { first.remove() }
        // Both locations share one cache; only the first has a saved scan.
        let second = try Fixture(cacheDirectory: first.cache.directory)
        defer { second.remove() }
        try first.saveScan()

        let model = DiskAnalysisModel(cache: first.cache)
        model.targets = [first.target, second.target]
        model.target = first.target
        #expect(model.phase == .loadingSavedScan)
        // Switch before the first location's snapshot has decoded.
        model.target = second.target

        await waitUntil("the second location settles") { model.phase != .loadingSavedScan }
        // Leave the first decode time to land, then check it was dropped.
        try? await Task.sleep(for: .milliseconds(500))
        #expect(model.target == second.target)
        #expect(Self.showsScanEmptyState(model), "the first location's scan must not appear")
        #expect(model.restoredAt == nil)
    }

    @Test func cancellingARestoreReturnsToTheEmptyState() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.saveScan()

        let model = DiskAnalysisModel(cache: fixture.cache)
        model.targets = [fixture.target]
        model.target = fixture.target
        #expect(model.phase == .loadingSavedScan)
        model.cancel()
        #expect(Self.showsScanEmptyState(model))

        // The decode that was in flight must not bring the tree back after the cancel.
        try? await Task.sleep(for: .milliseconds(500))
        #expect(Self.showsScanEmptyState(model))
    }
}
