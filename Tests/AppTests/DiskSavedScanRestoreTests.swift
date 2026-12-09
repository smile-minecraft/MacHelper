import DiskScan
import Foundation
@testable import MacHelper
import Testing

/// Restoring a saved scan when the Disk page opens or the location changes. While the snapshot
/// decodes, the page must not be in the state that draws the "Scan" empty state: that is the
/// flash of the start screen people saw before the chart appeared.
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

        init() throws {
            base = FileManager.default.temporaryDirectory
                .appending(path: "disk-saved-scan-\(UUID().uuidString)")
            folder = base.appending(path: "Scanned")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 4096).write(to: folder.appending(path: "file.bin"))
            cache = ScanResultCache(directory: base.appending(path: "scan-results"))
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
        #expect(model.restoredAt == fixture.scannedAt)
    }
}
